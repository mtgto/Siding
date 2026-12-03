import Foundation
import os

/// App Sandbox を外すと、UserDefaults と Application Support がコンテナ (`~/Library/Containers/<bundle id>/Data`) の外に変わる。
/// サンドボックスだったころの設定 (対象のリポジトリなど) とアーカイブを一度だけ持ってくる
nonisolated enum SandboxMigration {
    static let doneKey = "SandboxMigrationDone"

    /// AppKit や WebKit が書く値 (ウィンドウの位置など) は持ってこない
    private static let ignoredPrefixes = ["NS", "Apple", "com.apple.", "WebKit"]

    static func migrateIfNeeded(defaults: UserDefaults, appSupport: URL) {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return }
        let container = URL.homeDirectory.appending(path: "Library/Containers/\(bundleIdentifier)/Data")
        migrate(container: container, defaults: defaults, appSupport: appSupport, bundleIdentifier: bundleIdentifier)
    }

    /// - Parameters:
    ///   - container: サンドボックスのコンテナの `Data` ディレクトリ
    ///   - appSupport: いまの Application Support
    static func migrate(container: URL, defaults: UserDefaults, appSupport: URL, bundleIdentifier: String) {
        guard !defaults.bool(forKey: doneKey) else { return }
        defer { defaults.set(true, forKey: doneKey) }

        let plist = container.appending(path: "Library/Preferences/\(bundleIdentifier).plist")
        if let data = try? Data(contentsOf: plist),
           let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            for (key, value) in values
            where !ignoredPrefixes.contains(where: key.hasPrefix) && defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
            Log.store.info("migrated preferences from the sandbox container")
        }

        let source = container.appending(path: "Library/Application Support/Siding/archived.json")
        let destination = appSupport.appending(path: "Siding/archived.json")
        let fm = FileManager.default
        if fm.fileExists(atPath: source.path), !fm.fileExists(atPath: destination.path) {
            do {
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: source, to: destination)
            } catch {
                Log.store.error("failed to migrate archived.json: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
