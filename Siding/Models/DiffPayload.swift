import Foundation

// 差分ビュー (DiffView/src/protocol.ts) に渡すデータ。形を変えるときは両方を揃えること。
// JS 側は「値がない」を null で判定するので、nil のキーを省略する合成された Encodable は使わず、
// encode(to:) を自前で書いて null を出力する。

nonisolated struct CommentPayload: Encodable, Equatable, Sendable {
    let author: String?
    let bodyHTML: String
    let createdAt: Date
    let isPending: Bool
    let url: URL

    enum CodingKeys: String, CodingKey { case author, bodyHTML, createdAt, isPending, url }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(author, forKey: .author)
        try container.encode(bodyHTML, forKey: .bodyHTML)
        try container.encode(createdAt.formatted(.iso8601), forKey: .createdAt)
        try container.encode(isPending, forKey: .isPending)
        try container.encode(url.absoluteString, forKey: .url)
    }
}

nonisolated struct ThreadPayload: Encodable, Equatable, Sendable {
    let id: String
    let side: DiffSide
    let line: Int?
    let isResolved: Bool
    let isOutdated: Bool
    let comments: [CommentPayload]

    enum CodingKeys: String, CodingKey { case id, side, line, isResolved, isOutdated, comments }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(side, forKey: .side)
        try container.encode(line, forKey: .line)
        try container.encode(isResolved, forKey: .isResolved)
        try container.encode(isOutdated, forKey: .isOutdated)
        try container.encode(comments, forKey: .comments)
    }

    static func from(_ thread: ReviewThread) -> ThreadPayload {
        ThreadPayload(id: thread.id, side: thread.diffSide, line: thread.line, isResolved: thread.isResolved,
                      isOutdated: thread.isOutdated,
                      comments: thread.comments.map {
                          CommentPayload(author: $0.authorLogin, bodyHTML: $0.bodyHTML, createdAt: $0.createdAt,
                                         isPending: $0.isPending, url: $0.url)
                      })
    }

    /// 現在の差分の行に付けるスレッドと、ファイルの先頭にまとめる outdated のスレッドに分ける。
    /// outdated のスレッドは現在の行番号がない (あっても古い差分の行) ので、行には付けない
    static func split(_ threads: [ReviewThread]) -> (current: [ThreadPayload], outdated: [ThreadPayload]) {
        var current: [ThreadPayload] = []
        var outdated: [ThreadPayload] = []
        for thread in threads {
            if thread.line == nil || thread.isOutdated {
                outdated.append(from(thread))
            } else {
                current.append(from(thread))
            }
        }
        return (current, outdated)
    }
}

nonisolated struct FilePayload: Encodable, Equatable, Sendable {
    let path: String
    let previousPath: String?
    let baseContent: String?
    let headContent: String?
    let threads: [ThreadPayload]
    let outdatedThreads: [ThreadPayload]

    enum CodingKeys: String, CodingKey { case path, previousPath, baseContent, headContent, threads, outdatedThreads }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(path, forKey: .path)
        try container.encode(previousPath, forKey: .previousPath)
        try container.encode(baseContent, forKey: .baseContent)
        try container.encode(headContent, forKey: .headContent)
        try container.encode(threads, forKey: .threads)
        try container.encode(outdatedThreads, forKey: .outdatedThreads)
    }
}

/// 差分ビューに出す指摘のマーカー。行のある指摘だけ渡す
nonisolated struct FindingPayload: Encodable, Equatable, Sendable {
    let id: String
    let severity: Finding.Severity
    let title: String
    let side: DiffSide
    let line: Int
    let startLine: Int?

    enum CodingKeys: String, CodingKey { case id, severity, title, side, line, startLine }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(severity, forKey: .severity)
        try container.encode(title, forKey: .title)
        try container.encode(side, forKey: .side)
        try container.encode(line, forKey: .line)
        try container.encode(startLine, forKey: .startLine)
    }

    /// ファイル全体への指摘 (`line` がない) は差分の行に付けられないので nil
    static func from(_ finding: Finding) -> FindingPayload? {
        guard let line = finding.line else { return nil }
        return FindingPayload(id: finding.id, severity: finding.severity, title: finding.title, side: finding.side,
                              line: line, startLine: finding.startLine)
    }
}

/// 差分ビューでスクロールして強調する行
nonisolated struct LineRef: Encodable, Equatable, Sendable {
    let side: DiffSide
    let line: Int
}
