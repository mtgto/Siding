import Foundation
import Testing
@testable import Siding

struct SandboxMigrationTests {
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "SandboxMigrationTests-\(UUID().uuidString)")
        var container: URL { root.appending(path: "Containers/net.mtgto.Siding/Data") }
        var appSupport: URL { root.appending(path: "Application Support") }
        let suite = "SandboxMigrationTests-\(UUID().uuidString)"
        var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

        func writeContainerPreferences(_ values: [String: Any]) throws {
            let dir = container.appending(path: "Library/Preferences")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
            try data.write(to: dir.appending(path: "net.mtgto.Siding.plist"))
        }

        func writeContainerArchive(_ text: String) throws {
            let dir = container.appending(path: "Library/Application Support/Siding")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try text.write(to: dir.appending(path: "archived.json"), atomically: true, encoding: .utf8)
        }

        func migrate() {
            SandboxMigration.migrate(container: container, defaults: defaults, appSupport: appSupport, bundleIdentifier: "net.mtgto.Siding")
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: root)
            UserDefaults().removePersistentDomain(forName: suite)
        }
    }

    @Test func copiesPreferencesAndArchiveOnce() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        try f.writeContainerPreferences(["WatchedOwners": ["my-org"], "ReviewDiffStyle": "split", "NSWindow Frame main": "0 0 1 1"])
        try f.writeContainerArchive("[1]")
        f.defaults.set("unified", forKey: "ReviewDiffStyle")

        f.migrate()
        #expect(f.defaults.stringArray(forKey: "WatchedOwners") == ["my-org"])
        // サンドボックスを外した後に設定した値は上書きしない
        #expect(f.defaults.string(forKey: "ReviewDiffStyle") == "unified")
        // AppKit が書くウィンドウの位置などは持ってこない
        #expect(f.defaults.object(forKey: "NSWindow Frame main") == nil)
        let archive = try String(contentsOf: f.appSupport.appending(path: "Siding/archived.json"), encoding: .utf8)
        #expect(archive == "[1]")

        // 2 回目は何もしない
        f.defaults.removeObject(forKey: "WatchedOwners")
        f.migrate()
        #expect(f.defaults.object(forKey: "WatchedOwners") == nil)
    }

    @Test func doesNotOverwriteExistingArchive() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        try f.writeContainerArchive("[1]")
        let dest = f.appSupport.appending(path: "Siding/archived.json")
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "[2]".write(to: dest, atomically: true, encoding: .utf8)
        f.migrate()
        #expect(try String(contentsOf: dest, encoding: .utf8) == "[2]")
    }

    @Test func doesNothingWithoutContainer() {
        let f = Fixture()
        defer { f.cleanUp() }
        f.migrate()
        #expect(f.defaults.object(forKey: "WatchedOwners") == nil)
    }
}
