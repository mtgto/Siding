import Foundation
import Testing
import WebKit
@testable import Siding

struct ExternalLinkPolicyTests {
    @Test(arguments: [
        "https://example.com/",
        "http://example.com/path",
        "https://notgithub.com/",
        "https://github.com.example.com/",
    ])
    func opensOtherSitesInBrowser(_ text: String) {
        #expect(ExternalLinkPolicy.opensInBrowser(URL(string: text)!, navigationType: .linkActivated))
    }

    @Test(arguments: [
        "https://github.com/mtgto/Siding/pull/1",
        "https://GitHub.com/mtgto/Siding",
        "https://gist.github.com/mtgto/abc",
        "https://private-user-images.githubusercontent.com/1/2.png",
        "mailto:someone@example.com",
        "about:blank",
    ])
    func keepsGitHubAndNonHTTPLinks(_ text: String) {
        #expect(!ExternalLinkPolicy.opensInBrowser(URL(string: text)!, navigationType: .linkActivated))
    }

    @Test(arguments: [WKNavigationType.other, .formSubmitted, .reload, .backForward])
    func keepsNavigationsOtherThanLinkClicks(_ type: WKNavigationType) {
        #expect(!ExternalLinkPolicy.opensInBrowser(URL(string: "https://sso.example.com/login")!, navigationType: type))
    }
}
