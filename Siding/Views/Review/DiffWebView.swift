import os
import SwiftUI
import WebKit

/// 差分ビューの表示オプション (DiffView/src/protocol.ts の ViewOptions と同じ形)
nonisolated struct DiffViewOptions: Encodable, Equatable, Sendable {
    var diffStyle: String
    var expandAll: Bool
}

/// 差分ビュー (DiffView のバンドル) を表示する WebPage と、Swift → JS の呼び出しをまとめる。
/// JS の準備ができる (`ready` が届く) 前の呼び出しは、準備ができてから種類ごとに最後の 1 つだけ実行する。
@Observable
final class DiffWebController {
    let page: WebPage
    /// 差分のマーカーがクリックされたときに指摘の ID を受け取る
    @ObservationIgnored var onFindingClicked: (String) -> Void = { _ in }
    /// 指摘のカードのボタンが押されたときに、指摘の ID と操作を受け取る
    @ObservationIgnored var onFindingAction: (String, FindingAction) -> Void = { _, _ in }
    /// スレッドの「解決済みにする」「未解決に戻す」。引数はスレッドの ID と、するべき状態
    @ObservationIgnored var onSetThreadResolved: (String, Bool) -> Void = { _, _ in }
    /// スレッドの「返信…」。引数はスレッドの ID
    @ObservationIgnored var onReplyToThread: (String) -> Void = { _ in }
    /// 自分の未送信のコメントの「編集…」。引数はコメントの node ID
    @ObservationIgnored var onEditComment: (String) -> Void = { _ in }
    /// 自分の未送信の返信の「削除」。引数はコメントの node ID
    @ObservationIgnored var onDeleteComment: (String) -> Void = { _ in }
    /// 行を右クリックした。引数は右クリックした行 (選んだ範囲の中なら範囲全体)
    @ObservationIgnored var onLineContextMenu: (CodeReference) -> Void = { _ in }
    private let receiver = MessageReceiver()
    private var isReady = false
    private var pending = PendingCalls<@MainActor () async -> Void>()

    init() {
        var configuration = WebPage.Configuration()
        configuration.urlSchemeHandlers[URLScheme("siding-diff")!] = BundleSchemeHandler()
        configuration.userContentController.add(receiver, name: "siding")
        page = WebPage(configuration: configuration, navigationDecider: ExternalLinkDecider())
        receiver.onMessage = { [weak self] message in self?.handle(message) }
        page.load(URLRequest(url: URL(string: "siding-diff://app/index.html")!))
    }

    func showOverview(html: String) {
        perform(.content) { [page] in
            _ = try? await page.callJavaScript("window.siding.showOverview(html)", arguments: ["html": html])
        }
    }

    /// ファイルの差分を表示する。`reveal` があれば、描画のあとにその行までスクロールして強調する
    func showFile(_ payload: FilePayload, options: DiffViewOptions, findings: [FindingPayload], reveal: LineRef?) {
        guard let file = Self.json(payload), let options = Self.json(options), let findings = Self.json(findings) else { return }
        let reveal = reveal.flatMap(Self.json) ?? "null"
        perform(.content) { [page] in
            _ = try? await page.callJavaScript(
                "window.siding.showFile(JSON.parse(file), JSON.parse(options), JSON.parse(findings), JSON.parse(reveal))",
                arguments: ["file": file, "options": options, "findings": findings, "reveal": reveal])
        }
    }

    /// 表示中のファイルの指摘のマーカーだけを差し替える
    func setFindings(_ findings: [FindingPayload]) {
        guard let findings = Self.json(findings) else { return }
        perform(.findings) { [page] in
            _ = try? await page.callJavaScript("window.siding.setFindings(JSON.parse(findings))", arguments: ["findings": findings])
        }
    }

    /// 表示中のファイルの行までスクロールして強調する
    func revealLine(_ ref: LineRef) {
        guard let ref = Self.json(ref) else { return }
        perform(.reveal) { [page] in
            _ = try? await page.callJavaScript("window.siding.revealLine(JSON.parse(ref))", arguments: ["ref": ref])
        }
    }

    /// 表示中のファイルの先頭 (ファイル全体への指摘が出ているところ) までスクロールする
    func scrollToTop() {
        perform(.reveal) { [page] in
            _ = try? await page.callJavaScript("window.siding.scrollToTop()")
        }
    }

    func setOptions(_ options: DiffViewOptions) {
        guard let options = Self.json(options) else { return }
        perform(.options) { [page] in
            _ = try? await page.callJavaScript("window.siding.setOptions(JSON.parse(options))", arguments: ["options": options])
        }
    }

    private func perform(_ kind: PendingCalls<@MainActor () async -> Void>.Kind, _ action: @escaping @MainActor () async -> Void) {
        if isReady {
            Task { await action() }
        } else {
            pending.set(kind, action)
        }
    }

    private func handle(_ message: [String: Any]) {
        switch message["type"] as? String {
        case "ready":
            isReady = true
            let actions = pending.drain()
            // 順番どおりに実行する (内容を表示してから、オプション・マーカー・スクロールを当てる)
            if !actions.isEmpty {
                Task {
                    for action in actions { await action() }
                }
            }
        case "openURL":
            if let string = message["url"] as? String, let url = URL(string: string) {
                openExternally(url)
            }
        case "findingClicked":
            if let id = message["id"] as? String { onFindingClicked(id) }
        case "findingAction":
            if let id = message["id"] as? String, let action = (message["action"] as? String).flatMap(FindingAction.init(rawValue:)) {
                onFindingAction(id, action)
            }
        case "setThreadResolved":
            if let id = message["threadId"] as? String, let resolved = message["resolved"] as? Bool {
                onSetThreadResolved(id, resolved)
            }
        case "replyToThread":
            if let id = message["threadId"] as? String { onReplyToThread(id) }
        case "editComment":
            if let id = message["commentId"] as? String { onEditComment(id) }
        case "deleteComment":
            if let id = message["commentId"] as? String { onDeleteComment(id) }
        case "copyPath":
            if let path = message["path"] as? String { NSPasteboard.general.copyString(path) }
        case "lineContextMenu":
            if let path = message["path"] as? String,
               let side = (message["side"] as? String).flatMap(DiffSide.init(rawValue:)),
               let start = message["start"] as? Int, let end = message["end"] as? Int, start <= end {
                onLineContextMenu(CodeReference(path: path, side: side, lines: start...end))
            }
        case "lineClicked":
            // 行の選択はフェーズ 3 (指摘) で使う。いまはログだけ
            Log.review.debug("line clicked \(String(describing: message), privacy: .public)")
        case "error":
            Log.review.error("diff view error \(String(describing: message["message"]), privacy: .public)")
        default:
            break
        }
    }

    private static func json(_ value: some Encodable) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

extension Log {
    static let review = Logger(subsystem: "net.mtgto.Siding", category: "review")
}

extension NSPasteboard {
    func copyString(_ string: String) {
        clearContents()
        setString(string, forType: .string)
        Log.review.notice("copied to the clipboard: \(string, privacy: .public)")
    }

    func copyURL(_ url: URL) {
        clearContents()
        // NSURL を writeObjects すると public.url しか入らず、ターミナルや Slack に貼れない。
        // 同じアイテムに文字列としても入れておく。
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .URL)
        item.setString(url.absoluteString, forType: .string)
        writeObjects([item])
        Log.review.notice("copied to the clipboard: \(url.absoluteString, privacy: .public)")
    }
}

/// バンドルした差分ビュー (Siding/DiffViewDist の index.html と diffview.js) を `siding-diff://app/<ファイル名>` で配る。
/// diffview.js は約 22MB あるので、メインスレッドを止めないよう別のスレッドで読む
private nonisolated struct BundleSchemeHandler: URLSchemeHandler {
    func reply(for request: URLRequest) -> AsyncThrowingStream<URLSchemeTaskResult, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) { Self.serve(request, to: continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func serve(_ request: URLRequest, to continuation: AsyncThrowingStream<URLSchemeTaskResult, any Error>.Continuation) {
        guard let requestURL = request.url,
              let url = Bundle.main.url(forResource: requestURL.lastPathComponent, withExtension: nil),
              let data = try? Data(contentsOf: url) else {
            Log.web.error("diff view resource not found: \(request.url?.absoluteString ?? "nil", privacy: .public)")
            continuation.finish(throwing: URLError(.fileDoesNotExist))
            return
        }
        Log.web.debug("serving diff view resource \(url.lastPathComponent, privacy: .public) bytes=\(data.count, privacy: .public)")
        let mime = switch url.pathExtension {
        case "html": "text/html"
        case "js": "text/javascript"
        case "css": "text/css"
        default: "application/octet-stream"
        }
        continuation.yield(.response(URLResponse(url: requestURL, mimeType: mime, expectedContentLength: data.count, textEncodingName: "utf-8")))
        continuation.yield(.data(data))
        continuation.finish()
    }
}

/// 差分ビュー以外への遷移は WebView の中では行わず、既定のブラウザで開く
private struct ExternalLinkDecider: WebPage.NavigationDeciding {
    func decidePolicy(for action: WebPage.NavigationAction, preferences: inout WebPage.NavigationPreferences) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if url.scheme == "siding-diff" || url.scheme == "about" || url.scheme == "blob" { return .allow }
        openExternally(url)
        return .cancel
    }
}

/// http / https / mailto のリンクだけを既定のアプリで開く
private func openExternally(_ url: URL) {
    guard ExternalLinkPolicy.isWebOrMail(url) else {
        Log.web.notice("ignored a link that is not http, https or mailto: \(url.absoluteString, privacy: .public)")
        return
    }
    Log.web.notice("opening a link in the default app: \(url.absoluteString, privacy: .public)")
    NSWorkspace.shared.open(url)
}

/// JS → Swift のメッセージを受け取る
private final class MessageReceiver: NSObject, WKScriptMessageHandler {
    var onMessage: ([String: Any]) -> Void = { _ in }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let body = message.body as? [String: Any] {
            onMessage(body)
        }
    }
}
