import Foundation

/// 変更ファイルのツリーの 1 ノード。`children` が nil ならファイル。
/// `List(_:children:)` / `OutlineGroup` にそのまま渡せる形にしている。
nonisolated struct FileTreeNode: Identifiable, Hashable, Sendable {
    /// ディレクトリはパスの末尾に `/` を付ける (同名のファイルと区別するため)
    let id: String
    /// 表示名。子がディレクトリ 1 つだけのディレクトリはつなげて `app/models` のようにする
    let name: String
    let change: FileChange?
    let children: [FileTreeNode]?

    /// ディレクトリを先に、同じ階層は名前の昇順に並べる
    static func build(_ changes: [FileChange]) -> [FileTreeNode] {
        let root = Directory()
        for change in changes {
            var directory = root
            let components = change.path.split(separator: "/").map(String.init)
            for component in components.dropLast() {
                directory = directory.child(named: component)
            }
            directory.files.append(change)
        }
        return root.nodes(prefix: "")
    }
}

/// ツリーを組み立てる途中の可変なディレクトリ
private nonisolated final class Directory {
    var directories: [String: Directory] = [:]
    var files: [FileChange] = []

    func child(named name: String) -> Directory {
        if let existing = directories[name] { return existing }
        let created = Directory()
        directories[name] = created
        return created
    }

    func nodes(prefix: String) -> [FileTreeNode] {
        let directoryNodes = directories.keys.sorted().map { name -> FileTreeNode in
            var displayName = name
            var path = prefix + name + "/"
            var directory = directories[name]!
            // 子がディレクトリ 1 つだけなら 1 つのノードにつなげる (VSCode の compact folders と同じ)
            while directory.files.isEmpty, directory.directories.count == 1, let (childName, child) = directory.directories.first {
                displayName += "/" + childName
                path += childName + "/"
                directory = child
            }
            return FileTreeNode(id: path, name: displayName, change: nil, children: directory.nodes(prefix: path))
        }
        let fileNodes = files
            .sorted { $0.path < $1.path }
            .map { FileTreeNode(id: $0.path, name: String($0.path.split(separator: "/").last ?? Substring($0.path)), change: $0, children: nil) }
        return directoryNodes + fileNodes
    }
}
