import Foundation
import Testing
@testable import Siding

struct FileTreeTests {
    private func change(_ path: String, previousPath: String? = nil, status: FileChangeStatus = .modified) -> FileChange {
        FileChange(path: path, previousPath: previousPath, status: status, additions: 1, deletions: 0, hasPatch: true)
    }

    @Test func buildsDirectoriesFirstSortedByName() {
        let tree = FileTreeNode.build([change("b.rb"), change("c/y.rb"), change("a/x.rb")])
        #expect(tree.map(\.name) == ["a", "c", "b.rb"])
        #expect(tree[0].id == "a/")
        #expect(tree[0].children?.map(\.id) == ["a/x.rb"])
        #expect(tree[2].children == nil)
        #expect(tree[2].change?.path == "b.rb")
    }

    @Test func compactsSingleChildDirectories() {
        let tree = FileTreeNode.build([change("app/models/user.rb"), change("app/models/post.rb")])
        #expect(tree.count == 1)
        #expect(tree[0].name == "app/models")
        #expect(tree[0].id == "app/models/")
        #expect(tree[0].children?.map(\.name) == ["post.rb", "user.rb"])
    }

    @Test func doesNotCompactDirectoryWithFileAndDirectory() {
        let tree = FileTreeNode.build([change("app/a.rb"), change("app/models/b.rb")])
        #expect(tree[0].name == "app")
        #expect(tree[0].children?.map(\.name) == ["models", "a.rb"])
    }

    @Test func renamedFileAppearsAtNewPath() {
        let tree = FileTreeNode.build([change("new/name.rb", previousPath: "old/name.rb", status: .renamed)])
        #expect(tree[0].name == "new")
        #expect(tree[0].children?.first?.change?.previousPath == "old/name.rb")
    }

    @Test func buildsThreeThousandFilesQuickly() {
        let changes = (0..<3000).map { change("dir\($0 % 30)/sub\($0 % 7)/file\($0).rb") }
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = FileTreeNode.build(changes) }
        #expect(elapsed < .milliseconds(100))
    }
}
