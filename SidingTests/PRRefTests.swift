import Testing
@testable import Siding

struct PRRefTests {
    @Test(arguments: [
        "https://github.com/mtgto/macSKK/pull/524",
        "https://github.com/mtgto/macSKK/pull/524/",
        "https://github.com/mtgto/macSKK/pull/524/files",
        "https://github.com/mtgto/macSKK/pull/524/files#diff-abc",
        "https://github.com/mtgto/macSKK/pull/524#discussion_r123",
        "https://github.com/mtgto/macSKK/pull/524?notification_referrer_id=x",
        "http://github.com/mtgto/macSKK/pull/524",
        "https://www.github.com/mtgto/macSKK/pull/524",
        "github.com/mtgto/macSKK/pull/524",
        "  https://github.com/mtgto/macSKK/pull/524\n",
        "mtgto/macSKK#524",
        " mtgto/macSKK#524 ",
    ])
    func readsPullRequestReferences(_ text: String) {
        #expect(PRRef(text: text) == PRRef(owner: "mtgto", name: "macSKK", number: 524))
    }

    @Test(arguments: [
        "",
        "https://github.com/mtgto/macSKK",
        "https://github.com/mtgto/macSKK/issues/524",
        "https://github.com/mtgto/macSKK/pull/abc",
        "https://github.com/mtgto/macSKK/pull/0",
        "https://example.com/mtgto/macSKK/pull/524",
        "https://github.com//macSKK/pull/524",
        "mtgto/macSKK",
        "mtgto#524",
        "https://github.com/mtgto/macSKK/pull/+524",
        "https://github.com/mtgto/macSKK/pulls/524",
        "https://github.com/mtgto/macSKK/pull/99999999999999999999",
        "mtgto/macSKK#+524",
        "github.com/mtgto/macSKK#524",
        // 作業ディレクトリのパスを遡れる owner / name
        "../..#1",
        "mtgto/..#1",
        "./macSKK#1",
        "https://github.com/../macSKK/pull/1",
        "https://github.com/mtgto/../pull/1",
        // GitHub の owner / name に使えない文字
        "mt gto/macSKK#1",
        "mtgto/mac$SKK#1",
        "mtgto/macSKK;rm#1",
        "ｍｔｇｔｏ/macSKK#1",
    ])
    func rejectsOtherText(_ text: String) {
        #expect(PRRef(text: text) == nil)
    }

    @Test(arguments: ["mtgto", "mac-SKK", "repo.name", "under_score", ".github", "a..b"])
    func acceptsGitHubNames(_ name: Substring) {
        #expect(PRRef.isValidComponent(name))
    }
}
