import Foundation
import Observation
import os

/// リポジトリごとの置き場所の設定。UserDefaults の `WorkspaceConfigs` に JSON で保存する
@Observable
final class WorkspaceConfigStore {
    static let shared = WorkspaceConfigStore(defaults: .standard)

    private static let key = "WorkspaceConfigs"

    /// キーは `owner/name`
    private(set) var configs: [String: WorkspaceConfig]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        configs = Self.load(from: defaults)
    }

    func config(for repository: String) -> WorkspaceConfig? {
        configs[repository]
    }

    func save(_ config: WorkspaceConfig) {
        configs[config.repository] = config
        persist()
    }

    func remove(repository: String) {
        configs[repository] = nil
        persist()
    }

    private static func load(from defaults: UserDefaults) -> [String: WorkspaceConfig] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        do {
            let list = try JSONDecoder().decode([WorkspaceConfig].self, from: data)
            return Dictionary(list.map { ($0.repository, $0) }, uniquingKeysWith: { _, last in last })
        } catch {
            Log.store.error("failed to decode \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }

    private func persist() {
        let list = configs.values.sorted { $0.repository < $1.repository }
        do {
            defaults.set(try JSONEncoder().encode(list), forKey: Self.key)
        } catch {
            Log.store.error("failed to encode \(Self.key, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
