import SwiftUI

/// レビューウィンドウ右側の inspector。Claude の指摘 (未決 / 指摘する / 見送り) を並べる
struct FindingsListView: View {
    let list: FindingList
    /// PR の head。nil なら古いコミットの判定をしない
    let headSHA: String?
    /// 指摘ファイルのパス (書き直しの依頼に使う)
    let findingsPath: String
    let claude: ClaudePane?
    /// 選んでいる指摘の ID。差分のマーカーをクリックしたときも変わる
    @Binding var selection: String?
    /// 行を選んだときに、その指摘のファイルと行を開く
    let open: (Finding) -> Void
    /// GitHub に書き込んだあと (積んだ・外した) に呼ぶ。スレッドを取り直して差分を描き直す
    let afterWrite: () async -> Void

    @State private var queueTarget: Finding?
    @State private var dismissTarget: Finding?
    @State private var errorMessage: String?

    /// 行をクリックして選ぶ。List の選択は使わない (選択の背景がアクセントカラーで塗られ、詳細が読みにくいため)
    private func select(_ id: String) {
        selection = id
        if let finding = finding(for: id) { open(finding) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let problem = list.problem {
                ProblemBanner(problem: problem, canAskClaude: isClaudeRunning) { problems in
                    requestClaude(ClaudeLauncher.rewriteFindingsPrompt(path: findingsPath, problems: problems), id: nil, kind: "rewrite-file")
                }
                Divider()
            }
            ScrollViewReader { proxy in
                List {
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
        .sheet(item: $queueTarget) { finding in
            QueueFindingSheet(list: list, finding: finding, headSHA: headSHA ?? "", afterWrite: afterWrite)
        }
        .sheet(item: $dismissTarget) { finding in
            DismissFindingSheet(finding: finding) { reason in list.dismiss(finding.id, reason: reason) }
        }
        .alert("取り消せませんでした", isPresented: Binding { errorMessage != nil } set: { if !$0 { errorMessage = nil } }) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    /// 選んでいる行だけ、本文などの詳細とボタンを出す
    private func undecidedRow(_ finding: Finding) -> some View {
        let isStale = isStale(finding)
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
                        Button("指摘する…") { queueTarget = finding }
                            .disabled(isStale)
                        Button("見送り…") { dismissTarget = finding }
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
            if !isBusy { actions(for: finding, isStale: isStale) }
        }
    }

    private func decidedRow(_ decision: FindingDecision) -> some View {
        DecidedRow(
            decision: decision, isBusy: list.busyIDs.contains(decision.finding.id),
            isExpanded: selection == decision.finding.id
        ) { undo(decision) }
            .modifier(SelectableRow(isSelected: selection == decision.finding.id) { select(decision.finding.id) })
            .id(decision.finding.id)
    }

    @ViewBuilder
    private func actions(for finding: Finding, isStale: Bool) -> some View {
        Button("指摘する…") { queueTarget = finding }
            .disabled(isStale)
            .help(isStale ? FindingListError.staleCommit.localizedDescription : "")
        Button("見送り…") { dismissTarget = finding }
        Divider()
        claudeActions(for: finding, isStale: isStale)
    }

    /// Claude に頼む操作 (「…」のメニューと右クリックのメニュー)
    @ViewBuilder
    private func claudeActions(for finding: Finding, isStale: Bool) -> some View {
        Button("Claude と相談") {
            claude?.draft(ClaudeLauncher.discussPrompt(finding: finding))
            ReviewLog.shared.append(.claudeRequested(id: finding.id, kind: "discuss"), ref: list.ref, location: list.location)
        }
        .disabled(!isClaudeRunning)
        Button("Claude に修正案を試させる") {
            requestClaude(ClaudeLauncher.tryFixPrompt(finding: finding), id: finding.id, kind: "try-fix")
        }
        .disabled(!isClaudeRunning)
        if isStale, let headSHA {
            Button("Claude に再確認させる") {
                requestClaude(ClaudeLauncher.recheckPrompt(finding: finding, headSHA: headSHA), id: finding.id, kind: "recheck")
            }
            .disabled(!isClaudeRunning)
        }
    }

    private var isClaudeRunning: Bool { claude?.state == .running }

    private func isStale(_ finding: Finding) -> Bool {
        guard let headSHA else { return false }
        return list.isStale(finding, headSHA: headSHA)
    }

    private func finding(for id: String) -> Finding? {
        list.findings.first { $0.id == id } ?? list.record.decisions[id]?.finding
    }

    /// 依頼文を Claude のターミナルに送って、行動ログに残す
    private func requestClaude(_ prompt: String, id: String?, kind: String) {
        guard let claude, claude.state == .running else { return }
        Task { await claude.submit(prompt) }
        if kind == "try-fix", let id { list.requestFix(id) }
        ReviewLog.shared.append(.claudeRequested(id: id, kind: kind), ref: list.ref, location: list.location)
    }

    private func undo(_ decision: FindingDecision) {
        Task {
            do {
                try await list.undo(decision.finding.id)
                if decision.state == .queued { await afterWrite() }
            } catch {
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
                        Badge(text: "verified", color: .green)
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
    let undo: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    SeverityBadge(severity: decision.finding.severity)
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
                    if decision.state == .submitted {
                        Badge(text: "送信済み", color: .green)
                    } else {
                        Badge(text: "未送信", color: .purple)
                    }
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
            } else if isExpanded && decision.state != .submitted {
                Button("取り消す", action: undo)
                    .controlSize(.small)
                    .help(decision.state == .queued ? "pending review から外して未決に戻す" : "未決に戻す")
            }
        }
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

private struct SeverityBadge: View {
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

private struct Badge: View {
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
