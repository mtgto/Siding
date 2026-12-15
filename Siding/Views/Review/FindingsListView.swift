import SwiftUI

/// レビューウィンドウ右側の inspector。Claude の指摘 (未決 / 指摘する / 送信済み / 見送り) を並べる
struct FindingsListView: View {
    let list: FindingList
    /// 指摘の操作 (シートはレビューウィンドウが開く。差分ビューのカードと共通)
    let actions: FindingActionHandler
    /// 指摘ファイルのパス (書き直しの依頼に使う)
    let findingsPath: String
    /// 選んでいる指摘の ID。差分のマーカーをクリックしたときも変わる
    @Binding var selection: String?
    /// 行を選んだときに、その指摘のファイルと行を開く
    let open: (Finding) -> Void
    /// GitHub に書き込んだあと (積んだ・外した・返信を消した・resolve した) に呼ぶ。スレッドを取り直して差分を描き直す
    let afterWrite: () async -> Void

    @State private var errorTitle = ""
    @State private var errorMessage: String?

    /// 行をクリックして選ぶ。List の選択は使わない (選択の背景がアクセントカラーで塗られ、詳細が読みにくいため)
    private func select(_ id: String) {
        selection = id
        // 送信済みの行を開いたら、スレッドの最新のコメントまで見たことにする (「返信あり」が消える)
        if list.record.decisions[id]?.state == .submitted { list.markSeen(id) }
        if let finding = finding(for: id) { open(finding) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let problem = list.problem {
                ProblemBanner(problem: problem, canAskClaude: actions.canAskClaude) { problems in
                    actions.requestRewrite(path: findingsPath, problems: problems)
                }
                Divider()
            }
            ScrollViewReader { proxy in
                List {
                    Section("総評") {
                        SummaryCard(
                            summary: list.summary,
                            isStale: actions.headSHA.map { list.isSummaryStale(headSHA: $0) } ?? false,
                            canAskClaude: actions.canAskClaude,
                            hasFollowUpTargets: !followUpTargets.isEmpty,
                            request: { actions.requestSummary(followUpTargets) })
                    }
                    Section("未決 (\(list.undecided.count))") {
                        ForEach(list.undecided) { finding in
                            undecidedRow(finding)
                                .modifier(SelectableRow(isSelected: selection == finding.id) { select(finding.id) })
                                .id(finding.id)
                        }
                    }
                    Section("指摘する (\(list.queued.count))") {
                        ForEach(list.queued, id: \.finding.id) { decision in
                            decidedRow(decision)
                        }
                    }
                    Section {
                        ForEach(list.submitted, id: \.finding.id) { decision in
                            submittedRow(decision)
                        }
                    } header: {
                        submittedHeader
                    }
                    Section("見送り (\(list.dismissed.count))") {
                        ForEach(list.dismissed, id: \.finding.id) { decision in
                            decidedRow(decision)
                        }
                    }
                }
                .onChange(of: selection) { _, id in
                    guard let id else { return }
                    withAnimation { proxy.scrollTo(id) }
                }
            }
        }
        .alert(errorTitle, isPresented: Binding { errorMessage != nil } set: { if !$0 { errorMessage = nil } }) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    /// 選んでいる行だけ、本文などの詳細とボタンを出す
    private func undecidedRow(_ finding: Finding) -> some View {
        let isStale = actions.isStale(finding)
        let isBusy = list.busyIDs.contains(finding.id)
        let isSelected = selection == finding.id
        let progress = list.fixProgress(of: finding.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                FindingSummary(finding: finding, isStale: isStale, fixProgress: progress, isExpanded: isSelected)
                Spacer(minLength: 4)
                if isBusy {
                    ProgressView().controlSize(.small)
                }
            }
            if isSelected {
                FindingDetails(finding: finding, fixProgress: progress)
                if !isBusy {
                    HStack {
                        Button("指摘する…") { actions.perform(.queue, on: finding) }
                            .disabled(isStale)
                        Button("見送り…") { actions.perform(.dismiss, on: finding) }
                        Menu {
                            claudeActions(for: finding, isStale: isStale)
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, isSelected ? 4 : 0)
        .contextMenu {
            if !isBusy {
                actions(for: finding, isStale: isStale)
                Divider()
            }
            CopyFindingIDButton(id: finding.id)
        }
    }

    /// 「送信済み」の見出し
    private var submittedHeader: some View {
        Text("送信済み (\(list.submitted.count))")
    }

    /// 対応状況を確かめる送信済みの指摘 (解決済みとスレッドが見つからないものは除く)
    private var followUpTargets: [(finding: Finding, commentURL: URL)] {
        list.submitted.compactMap { decision in
            let state = list.followUp(for: decision).state
            guard state != .resolved, state != .missing,
                  let url = FollowUp.thread(for: decision, in: list.threads)?.comments.first?.url
            else { return nil }
            return (list.latestFinding(for: decision), url)
        }
    }

    private func submittedRow(_ decision: FindingDecision) -> some View {
        let id = decision.finding.id
        let latest = list.latestFinding(for: decision)
        let replyDraft = list.unansweredReplyDraft(for: decision)
        return SubmittedFindingRow(
            decision: decision, latest: latest, followUp: list.followUp(for: decision),
            thread: FollowUp.thread(for: decision, in: list.threads), headSHA: actions.headSHA,
            isBusy: list.busyIDs.contains(id), replyDraft: replyDraft,
            isExpanded: selection == id, canAskClaude: actions.canAskClaude,
            reply: { actions.reply(to: decision, draft: replyDraft) },
            setResolved: { resolved in
                write(failure: resolved ? "解決済みにできませんでした" : "未解決に戻せませんでした") {
                    try await list.setResolved(id, resolved: resolved)
                }
            },
            editComment: { comment in actions.editReply(comment, in: decision) },
            deleteComment: { comment in
                write(failure: "返信を削除できませんでした") {
                    try await list.deletePendingReply(id, commentID: comment.id)
                }
            },
            askReplyDraft: { url in actions.requestReplyDraft(latest, commentURL: url) })
            .contextMenu { CopyFindingIDButton(id: id) }
            .modifier(SelectableRow(isSelected: selection == id) { select(id) })
            .id(id)
    }

    /// GitHub に書き込み、成功したらスレッドを取り直す (FindingList の threads は次の reconcile まで古いため)
    private func write(failure title: String, _ operation: @escaping () async throws -> Void) {
        Task {
            do {
                try await operation()
                await afterWrite()
            } catch {
                errorTitle = title
                errorMessage = error.localizedDescription
            }
        }
    }

    private func decidedRow(_ decision: FindingDecision) -> some View {
        DecidedRow(
            decision: decision, isBusy: list.busyIDs.contains(decision.finding.id),
            isExpanded: selection == decision.finding.id,
            edit: { actions.editQueued(decision) }
        ) { undo(decision) }
            .contextMenu { CopyFindingIDButton(id: decision.finding.id) }
            .modifier(SelectableRow(isSelected: selection == decision.finding.id) { select(decision.finding.id) })
            .id(decision.finding.id)
    }

    @ViewBuilder
    private func actions(for finding: Finding, isStale: Bool) -> some View {
        Button("指摘する…") { actions.perform(.queue, on: finding) }
            .disabled(isStale)
            .help(isStale ? FindingListError.staleCommit.localizedDescription : "")
        Button("見送り…") { actions.perform(.dismiss, on: finding) }
        Divider()
        claudeActions(for: finding, isStale: isStale)
    }

    /// Claude に頼む操作 (「…」のメニューと右クリックのメニュー)
    @ViewBuilder
    private func claudeActions(for finding: Finding, isStale: Bool) -> some View {
        Button("Claude と相談") { actions.perform(.discuss, on: finding) }
            .disabled(!actions.canAskClaude)
        Button("Claude に修正案を試させる") { actions.perform(.tryFix, on: finding) }
            .disabled(!actions.canAskClaude)
        if isStale {
            Button("Claude に再確認させる") { actions.perform(.recheck, on: finding) }
                .disabled(!actions.canAskClaude)
        }
    }

    private func finding(for id: String) -> Finding? {
        list.findings.first { $0.id == id } ?? list.record.decisions[id]?.finding
    }

    private func undo(_ decision: FindingDecision) {
        Task {
            do {
                try await list.undo(decision.finding.id)
                if decision.state == .queued { await afterWrite() }
            } catch {
                errorTitle = "取り消せませんでした"
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// 置き場所が決まっていないときの inspector
struct FindingsPlaceholder: View {
    let needsLocationChoice: Bool

    var body: some View {
        ContentUnavailableView {
            Label("指摘はありません", systemImage: "checklist")
        } description: {
            Text(needsLocationChoice
                 ? "Claude を起動する置き場所を選ぶと、Claude の指摘がここに出ます"
                 : "このリポジトリの置き場所を設定すると、Claude の指摘がここに出ます")
        }
    }
}

/// 指摘のタイトル、場所、バッジ
private struct FindingSummary: View {
    let finding: Finding
    let isStale: Bool
    let fixProgress: FindingList.FixProgress
    /// 選んでいる行は見出しを省略しない
    let isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                SeverityBadge(severity: finding.severity)
                FindingIDLabel(id: finding.id)
                Text(finding.title)
                    .lineLimit(isExpanded ? nil : 2)
                    .fixedSize(horizontal: false, vertical: isExpanded)
            }
            Text(verbatim: finding.locationLabel)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
            if finding.suggestion != nil || finding.verified != nil || isStale || fixProgress != .none {
                HStack(spacing: 4) {
                    if finding.suggestion != nil {
                        Badge(text: "修正案あり", color: .blue)
                    }
                    if finding.verified != nil, fixProgress != .failed {
                        Badge(text: "テスト済み", color: .green)
                    }
                    if isStale {
                        Badge(text: "古いコミット", color: .orange)
                            .help(FindingListError.staleCommit.localizedDescription)
                    }
                    // 経過時間で幅が毎秒変わるので、バッジより後ろに置く
                    switch fixProgress {
                    case .requested(let since):
                        Spacer(minLength: 4)
                        Text("修正案を依頼済み (\(since, style: .relative)前)")
                            .font(.caption2.monospacedDigit())
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                        ProgressView().controlSize(.mini)
                    case .trying(let since):
                        Spacer(minLength: 4)
                        Text("修正案を試し中 (\(since, style: .relative)前から)")
                            .font(.caption2.monospacedDigit())
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                        ProgressView().controlSize(.mini)
                    case .failed:
                        Badge(text: "修正案を試せなかった", color: .red)
                    case .none, .verified:
                        EmptyView()
                    }
                }
            }
        }
    }
}

/// クリックで選べる行。選んでいる行は灰色の背景にする
private struct SelectableRow: ViewModifier {
    let isSelected: Bool
    let select: () -> Void

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: select)
            .listRowBackground(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
                    .padding(.horizontal, 4)
            )
    }
}

/// 選んでいる未決の指摘の本文、修正案、テストの結果
private struct FindingDetails: View {
    let finding: Finding
    let fixProgress: FindingList.FixProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(finding.body)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let suggestion = finding.suggestion {
                Text(suggestion)
                    .font(.caption.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
            }
            if let verified = finding.verified {
                Label {
                    Text(verified)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } icon: {
                    Image(systemName: fixProgress == .failed ? "xmark.circle" : "checkmark.circle")
                        .foregroundStyle(fixProgress == .failed ? .red : .green)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

/// 「指摘する」「見送り」に移した指摘の行
private struct DecidedRow: View {
    let decision: FindingDecision
    let isBusy: Bool
    /// 選んでいる行は省略せずに出し、「取り消す」も出す
    let isExpanded: Bool
    /// 積んだ指摘の本文を編集する
    let edit: () -> Void
    let undo: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        SeverityBadge(severity: decision.finding.severity)
                        FindingIDLabel(id: decision.finding.id)
                        Text(decision.finding.title)
                            .lineLimit(isExpanded ? nil : 2)
                            .fixedSize(horizontal: false, vertical: isExpanded)
                    }
                    Text(verbatim: decision.finding.locationLabel)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    switch decision.state {
                    case .queued, .submitted:
                        // 送信済みは SubmittedFindingRow で出すので、ここに来るのは未送信だけ
                        Badge(text: "未送信", color: .purple)
                        if let body = decision.postedBody {
                            Text(body)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(isExpanded ? nil : 3)
                                .fixedSize(horizontal: false, vertical: isExpanded)
                                .textSelection(.enabled)
                        }
                    case .dismissed:
                        if let reason = decision.dismissReason {
                            Text("理由: \(reason)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 4)
                if isBusy {
                    ProgressView().controlSize(.small)
                }
            }
            // 未決の行と同じく、ボタンは本文の下に並べる
            if isExpanded && !isBusy {
                HStack {
                    if decision.state == .queued {
                        Button("編集…", action: edit)
                            .help("pending review に積んだ本文を直す")
                    }
                    Button("取り消す", action: undo)
                        .help(decision.state == .queued ? "pending review から外して未決に戻す" : "未決に戻す")
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, isExpanded ? 4 : 0)
    }
}

/// 指摘ファイルの問題。読めないときは目立たせ、読みに行けないときは控えめに 1 行
private struct ProblemBanner: View {
    let problem: FindingList.Problem
    let canAskClaude: Bool
    let askClaude: ([String]) -> Void

    var body: some View {
        switch problem {
        case .unreadable(let reason):
            banner(title: "指摘ファイルを読めません", details: [reason])
        case .invalidEntries(let problems):
            banner(title: "読めなかった指摘が \(problems.count) 件あります", details: problems)
        case .unreachable(let message):
            Label("指摘ファイルを読みに行けません: \(message)", systemImage: "wifi.exclamationmark")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(message)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        }
    }

    private func banner(title: String, details: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.headline)
            ForEach(Array(details.prefix(5).enumerated()), id: \.offset) { _, detail in
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            if details.count > 5 {
                Text("ほか \(details.count - 5) 件")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Claude に書き直しを頼む") { askClaude(details) }
                .controlSize(.small)
                .disabled(!canAskClaude)
                .help(canAskClaude ? "指摘ファイルを形式どおりに書き直すよう Claude に頼む" : "Claude が起動しているときに使えます")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.orange.opacity(0.1))
    }
}

/// 指摘の ID (f1 など)。Claude と相談するときに指摘を指せるようにする。
/// タイトルが省略されても見えるようにタイトルの前に置き、塗りの SeverityBadge と区別できるように枠線だけにする
struct FindingIDLabel: View {
    let id: String

    var body: some View {
        Text(verbatim: id)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.tertiary) }
            .fixedSize()
    }
}

/// 右クリックのメニューの「ID をコピー」
struct CopyFindingIDButton: View {
    let id: String

    var body: some View {
        Button("ID “\(id)” をコピー") { NSPasteboard.general.copyString(id) }
    }
}

struct SeverityBadge: View {
    let severity: Finding.Severity

    var body: some View {
        Badge(text: severity.rawValue, color: color)
    }

    private var color: Color {
        switch severity {
        case .must: .red
        case .ask: .orange
        case .nits: .gray
        }
    }
}

struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(verbatim: text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
    }
}

extension Finding {
    /// `path:line` (範囲なら `path:start-line`)。ファイル全体への指摘はパスだけ
    var locationLabel: String {
        guard let line else { return path }
        if let startLine { return "\(path):\(startLine)-\(line)" }
        return "\(path):\(line)"
    }
}

extension ReviewThread {
    /// `path:line`。outdated で現在の行がなければ元の行、それもなければパスだけ
    var locationLabel: String {
        guard let line = line ?? originalLine else { return path }
        return "\(path):\(line)"
    }
}
