import SwiftUI

/// 左側のファイルツリー。先頭に仮想ファイル「PR概要」を置く。
struct FileTreeView: View {
    let tree: [FileTreeNode]
    let commentCounts: [String: Int]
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
                TreeRow(node: node, commentCounts: commentCounts, collapsed: $collapsed)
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
    @Binding var collapsed: Set<String>

    var body: some View {
        if let children = node.children {
            DisclosureGroup(isExpanded: Binding {
                !collapsed.contains(node.id)
            } set: { expanded in
                if expanded { collapsed.remove(node.id) } else { collapsed.insert(node.id) }
            }) {
                ForEach(children) { child in
                    TreeRow(node: child, commentCounts: commentCounts, collapsed: $collapsed)
                }
            } label: {
                Label(node.name, systemImage: "folder")
            }
            .tag(node.id)
        } else if let change = node.change {
            FileRow(name: node.name, change: change, commentCount: commentCounts[change.path] ?? 0)
                .tag(node.id)
        }
    }
}

private struct FileRow: View {
    let name: String
    let change: FileChange
    let commentCount: Int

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
    }

    private var row: some View {
        HStack(spacing: 6) {
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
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
