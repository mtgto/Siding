import SwiftUI

/// 左側のファイルツリー。先頭に仮想ファイル「PR概要」を置く。
struct FileTreeView: View {
    let tree: [FileTreeNode]
    @Binding var selection: ReviewItem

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
            Label("PR概要", systemImage: "doc.text")
                .tag(Self.overviewID)
            OutlineGroup(tree, children: \.children) { node in
                if let change = node.change {
                    FileRow(name: node.name, change: change)
                        .tag(node.id)
                } else {
                    Label(node.name, systemImage: "folder")
                        .tag(node.id)
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 220, ideal: 280)
    }
}

private struct FileRow: View {
    let name: String
    let change: FileChange

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .accessibilityLabel(statusLabel)
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Text(verbatim: "+\(change.additions) −\(change.deletions)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .help(change.previousPath.map { "\(change.path)\n(元: \($0))" } ?? change.path)
    }

    private var icon: String {
        switch change.status {
        case .added, .copied: "plus.square"
        case .removed: "minus.square"
        case .renamed: "arrow.right.square"
        default: "pencil.and.outline"
        }
    }

    private var color: Color {
        switch change.status {
        case .added, .copied: .green
        case .removed: .red
        case .renamed: .blue
        default: .orange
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
