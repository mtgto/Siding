import os
import SwiftUI
import WebKit

/// WebKit for SwiftUI でアプリ内に GitHub を表示する。
/// WebPage は既定で永続的な WKWebsiteDataStore を使うため、github.com のログインは再起動後も残る。
/// GitHub 以外へのリンクをクリックしたときは、既定のブラウザで開く。
struct PRWebView: View {
    let url: URL
    @State private var page = WebPage(navigationDecider: GitHubOnlyLinkDecider())
    @Environment(\.openURL) private var openURL

    var body: some View {
        WebView(page)
            .onAppear { load() }
            .onChange(of: url) { _, _ in load() }
            .toolbar {
                ToolbarItemGroup {
                    Button("戻る", systemImage: "chevron.backward") {
                        if let item = page.backForwardList.backList.last {
                            page.load(item)
                        }
                    }
                    .disabled(page.backForwardList.backList.isEmpty)

                    Button("進む", systemImage: "chevron.forward") {
                        if let item = page.backForwardList.forwardList.first {
                            page.load(item)
                        }
                    }
                    .disabled(page.backForwardList.forwardList.isEmpty)

                    if page.isLoading {
                        Button("中止", systemImage: "xmark") { page.stopLoading() }
                    } else {
                        Button("再読み込み", systemImage: "arrow.clockwise") { page.reload() }
                    }

                    Button("ブラウザで開く", systemImage: "safari") {
                        openURL(page.url ?? url)
                    }
                }
            }
    }

    private func load() {
        page.load(URLRequest(url: url))
    }
}

/// GitHub 以外の http(s) へのリンクをクリックしたときは WebView の中では開かず、既定のブラウザで開く
private struct GitHubOnlyLinkDecider: WebPage.NavigationDeciding {
    func decidePolicy(for action: WebPage.NavigationAction, preferences: inout WebPage.NavigationPreferences) async -> WKNavigationActionPolicy {
        guard let url = action.request.url,
              ExternalLinkPolicy.opensInBrowser(url, navigationType: action.navigationType)
        else { return .allow }
        Log.web.notice("clicked a link outside GitHub, opening in the default browser: \(url.absoluteString, privacy: .public)")
        NSWorkspace.shared.open(url)
        return .cancel
    }
}

nonisolated enum ExternalLinkPolicy {
    /// 既定のブラウザで開くか。利用者がクリックしたリンクだけを対象にする。
    /// リダイレクトやフォームの送信 (SSO のログインなど) で GitHub の外へ移るのは WebView の中で続ける
    static func opensInBrowser(_ url: URL, navigationType: WKNavigationType) -> Bool {
        guard navigationType == .linkActivated,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host()?.lowercased()
        else { return false }
        return !isGitHub(host)
    }

    /// 差分ビューから外部のアプリに渡してよいリンクか。`file:` や独自スキームのリンクは開かない
    static func isWebOrMail(_ url: URL) -> Bool {
        ["http", "https", "mailto"].contains(url.scheme?.lowercased())
    }

    /// github.com と githubusercontent.com (添付ファイルなど)、それらのサブドメイン
    static func isGitHub(_ host: String) -> Bool {
        ["github.com", "githubusercontent.com"].contains { host == $0 || host.hasSuffix(".\($0)") }
    }
}
