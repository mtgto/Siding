import Foundation
import Observation
import os

/// リポジトリの置き場所の設定。UserDefaults の `WorkspaceConfigs` に JSON で保存する。
/// 1 つのリポジトリに複数の置き場所を持てる
@Observable
final class WorkspaceConfigStore {
    static let shared = WorkspaceConfigStore(defaults: .standard)

    private static let key = "WorkspaceConfigs"

    private(set) var configs: [UUID: WorkspaceConfig]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        configs = Self.load(from: defaults)
        // id がなかったころのデータには読むたびに新しい id が付くので、付けた id を保存しておく
        if !configs.isEmpty { persist() }
    }

    /// リポジトリの置き場所を名前順に返す
    func configs(for repository: String) -> [WorkspaceConfig] {
        configs.values
            .filter { $0.repository == repository }
            .sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
    }

    func config(id: UUID) -> WorkspaceConfig? {
        configs[id]
    }

    /// 同じ id があれば置き換える
    func save(_ config: WorkspaceConfig) {
        configs[config.id] = config
        persist()
    }

    func remove(id: UUID) {
        configs[id] = nil
        persist()
    }

    private static func load(from defaults: UserDefaults) -> [UUID: WorkspaceConfig] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        do {
            // 1 件読めないだけで全部の置き場所を失わないよう、1 件ずつ読んで、読めないものは捨てる
            let results = try JSONDecoder().decode([DecodeResult].self, from: data)
            var list: [WorkspaceConfig] = []
            for result in results {
                switch result.value {
                case .success(let config):
                    list.append(config)
                case .failure(let error):
                    Log.store.error("skipped a config in \(key, privacy: .public): \(String(describing: error), privacy: .public)")
                }
            }
            return Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        } catch {
            Log.store.error("failed to decode \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return [:]
        }
    }

    private func persist() {
        let list = configs.values.sorted { ($0.repository, $0.name, $0.id.uuidString) < ($1.repository, $1.name, $1.id.uuidString) }
        do {
            defaults.set(try JSONEncoder().encode(list), forKey: Self.key)
        } catch {
            Log.store.error("failed to encode \(Self.key, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// 配列の要素を 1 件ずつ読んだ結果
private nonisolated struct DecodeResult: Decodable {
    let value: Result<WorkspaceConfig, any Error>

    init(from decoder: any Decoder) throws {
        value = Result { try WorkspaceConfig(from: decoder) }
    }
}
