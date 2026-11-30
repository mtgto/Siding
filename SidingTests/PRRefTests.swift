import Testing
@testable import Siding

struct PRRefTests {
    @Test(arguments: [
        "https://github.com/mtgto/Siding/pull/524",
        "https://github.com/mtgto/Siding/pull/524/",
        "https://github.com/mtgto/Siding/pull/524/files",
        "https://github.com/mtgto/Siding/pull/524/files#diff-abc",
        "https://github.com/mtgto/Siding/pull/524#discussion_r123",
        "https://github.com/mtgto/Siding/pull/524?notification_referrer_id=x",
        "http://github.com/mtgto/Siding/pull/524",
        "https://www.github.com/mtgto/Siding/pull/524",
        "github.com/mtgto/Siding/pull/524",
        "  https://github.com/mtgto/Siding/pull/524\n",
        "mtgto/Siding#524",
        " mtgto/Siding#524 ",
    ])
    func readsPullRequestReferences(_ text: String) {
        #expect(PRRef(text: text) == PRRef(owner: "mtgto", name: "Siding", number: 524))
    }

    @Test(arguments: [
        "",
        "https://github.com/mtgto/Siding",
        "https://github.com/mtgto/Siding/issues/524",
        "https://github.com/mtgto/Siding/pull/abc",
        "https://github.com/mtgto/Siding/pull/0",
        "https://example.com/mtgto/Siding/pull/524",
        "https://github.com//Siding/pull/524",
        "mtgto/Siding",
        "mtgto#524",
        "https://github.com/mtgto/Siding/pull/+524",
        "https://github.com/mtgto/Siding/pulls/524",
        "https://github.com/mtgto/Siding/pull/99999999999999999999",
        "mtgto/Siding#+524",
        "github.com/mtgto/Siding#524",
        // 作業ディレクトリのパスを遡れる owner / name
        "../..#1",
        "mtgto/..#1",
        "./Siding#1",
        "https://github.com/../Siding/pull/1",
        "https://github.com/mtgto/../pull/1",
        // GitHub の owner / name に使えない文字
        "mt gto/Siding#1",
        "mtgto/Sid$ing#1",
        "mtgto/Siding;rm#1",
        "ｍｔｇｔｏ/Siding#1",
    ])
    func rejectsOtherText(_ text: String) {
        #expect(PRRef(text: text) == nil)
    }

    @Test(arguments: ["mtgto", "Siding-app", "repo.name", "under_score", ".github", "a..b"])
    func acceptsGitHubNames(_ name: Substring) {
        #expect(PRRef.isValidComponent(name))
    }
}
