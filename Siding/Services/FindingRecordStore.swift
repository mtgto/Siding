import Foundation
import os

/// 指摘の決定を「PR + 置き場所」ごとの JSON ファイルに保存する (`ArchiveStore` と同じ流儀)。
nonisolated enum FindingRecordStore {
    /// `<root>/<owner>/<name>/pr-<n>@<location>.json`
    static func url(for ref: PRRef, location: UUID, root: URL) -> URL {
        root.appending(path: ref.owner).appending(path: ref.name)
            .appending(path: "pr-\(ref.number)@\(location.uuidString).json")
    }

    static func load(from url: URL) -> FindingRecord {
        guard let data = try? Data(contentsOf: url) else { return FindingRecord() }
        do {
            return try JSONDecoder().decode(FindingRecord.self, from: data)
        } catch {
            Log.store.error("failed to decode \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return FindingRecord()
        }
    }

    /// 記録を消す。ないときは何もしない
    static func remove(at url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
        } catch {
            Log.store.error("failed to remove \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    static func save(_ record: FindingRecord, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(record).write(to: url, options: .atomic)
        } catch {
            Log.store.error("failed to save \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
