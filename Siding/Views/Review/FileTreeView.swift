import SwiftUI

/// 左側のファイルツリー。先頭に仮想ファイル「PR概要」を置く。
struct FileTreeView: View {
    let tree: [FileTreeNode]
    let commentCounts: [String: Int]
    let viewedStates: [String: FileViewedState]
    /// Viewed を付け外しする (パス, Viewed にするか)。付け外しできなければ nil
    let setViewed: ((String, Bool) -> Void)?
    @Binding var selection: ReviewItem
    /// 閉じたディレクトリの ID。最初はすべて開いておきたいので、開いているものではなく閉じたものを覚える
    @State private var collapsed: Set<String> = []

    /// List の選択はノードの ID (文字列) で持つ。PR概要はこの ID、ディレクトリは選択しても無視する
    private static let overviewID = "\u{0}overview"

    private var listSelection: Binding<String?> {
        Binding {
            switch selection {
            case .overview: Self.overviewID
            case .file(let path): path
            }
        } set: { id in
            guard let id else { return }
            if id == Self.overviewID {
                selection = .overview
            } else if !id.hasSuffix("/") {
                selection = .file(id)
            }
        }
    }

    var body: some View {
        List(selection: listSelection) {
            // ファイルの行と同じく octicons にする (GitHub の PR のアイコン)
            Label {
                Text("PR概要")
            } icon: {
                Image("OcticonGitPullRequest")
            }
            .tag(Self.overviewID)
            ForEach(tree) { node in
                TreeRow(node: node, commentCounts: commentCounts, viewedStates: viewedStates, setViewed: setViewed, collapsed: $collapsed)
            }
        }
        // Xcode のナビゲータに近い詰まった行にする (システムのサイドバーサイズ「中」だと行が高い)
        .environment(\.sidebarRowSize, .small)
        .navigationSplitViewColumnWidth(min: 220, ideal: 280)
    }
}

/// ディレクトリなら DisclosureGroup で子を並べる (OutlineGroup は最初に閉じた状態になるため使わない)
private struct TreeRow: View {
    let node: FileTreeNode
    let commentCounts: [String: Int]
    let viewedStates: [String: FileViewedState]
    let setViewed: ((String, Bool) -> Void)?
    @Binding var collapsed: Set<String>

    var body: some View {
        if let children = node.children {
            DisclosureGroup(isExpanded: Binding {
                !collapsed.contains(node.id)
            } set: { expanded in
                if expanded { collapsed.remove(node.id) } else { collapsed.insert(node.id) }
            }) {
                ForEach(children) { child in
                    TreeRow(node: child, commentCounts: commentCounts, viewedStates: viewedStates, setViewed: setViewed, collapsed: $collapsed)
                }
            } label: {
                Label {
                    HStack {
                        Text(node.name)
                        Spacer()
                        if allViewed(node) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .help("すべてのファイルが Viewed です")
                        }
                    }
                } icon: {
                    Image(systemName: "folder")
                }
            }
            .tag(node.id)
        } else if let change = node.change {
            FileRow(name: node.name, change: change, commentCount: commentCounts[change.path] ?? 0,
                    viewedState: viewedStates[change.path] ?? .unviewed, setViewed: setViewed)
                .tag(node.id)
        }
    }

    private func allViewed(_ node: FileTreeNode) -> Bool {
        if let children = node.children { return children.allSatisfy(allViewed) }
        return node.change.map { viewedStates[$0.path] == .viewed } ?? false
    }
}

private struct FileRow: View {
    let name: String
    let change: FileChange
    let commentCount: Int
    let viewedState: FileViewedState
    let setViewed: ((String, Bool) -> Void)?
    @State private var isHovered = false

    var body: some View {
        // Label にして、PR概要やディレクトリとアイコンの列をそろえる
        Label {
            row
        } icon: {
            Image(icon)
                .foregroundStyle(color)
                .accessibilityLabel(statusLabel)
        }
        .help(change.previousPath.map { "\(change.path)\n(元: \($0))" } ?? change.path)
        .onHover { isHovered = $0 }
        .contextMenu {
            if let setViewed {
                Button(viewedState == .viewed ? "Viewed を外す" : "Viewed にする") { setViewed(change.path, viewedState != .viewed) }
            }
            Button("パスをコピー", systemImage: "doc.on.doc") { NSPasteboard.general.copyString(change.path) }
        }
    }

    private var row: some View {
        HStack(spacing: 6) {
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(viewedState == .viewed ? .secondary : .primary)
            Spacer()
            if commentCount > 0 {
                Label("\(commentCount)", systemImage: "bubble.left")
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("インラインコメント \(commentCount) 件")
            }
            Text(verbatim: "+\(change.additions) −\(change.deletions)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            if let setViewed {
                Button { setViewed(change.path, viewedState != .viewed) } label: { viewedMark }
                    .buttonStyle(.borderless)
                    .labelStyle(.iconOnly)
                    // Viewed でないファイルの丸はホバー中だけ出す。消えている間も幅を取って列をそろえる
                    .opacity(viewedState == .unviewed && !isHovered ? 0 : 1)
            }
        }
    }

    @ViewBuilder
    private var viewedMark: some View {
        switch viewedState {
        case .viewed:
            Label("Viewed を外す", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .help("Viewed を外す")
        case .dismissed:
            Label("Viewed にする", systemImage: "checkmark.circle")
                .foregroundStyle(.orange)
                .help("Viewed にした後に変更されました (クリックで Viewed にする)")
        case .unviewed:
            Label("Viewed にする", systemImage: "circle")
                .foregroundStyle(.tertiary)
                .help("Viewed にする")
        }
    }

    /// GitHub の PR の Files タブと同じ octicons (Assets.xcassets)
    private var icon: String {
        switch change.status {
        case .added, .copied: "OcticonFileAdded"
        case .removed: "OcticonFileRemoved"
        case .renamed: "OcticonFileMoved"
        default: "OcticonFileDiff"
        }
    }

    private var color: Color {
        switch change.status {
        case .added, .copied: .green
        case .removed: .red
        // GitHub と同じく、変更とリネームはグレー
        default: .secondary
        }
    }

    private var statusLabel: String {
        switch change.status {
        case .added: "追加"
        case .copied: "コピー"
        case .removed: "削除"
        case .renamed: "リネーム"
        default: "変更"
        }
    }
}
