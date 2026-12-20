import Foundation
import Testing
@testable import Siding

struct ClaudeLocationChooserTests {
    private let web = WorkspaceConfig(
        name: "web", repository: "octo/app", location: .kubernetes(context: "ctx", namespace: "ns", pod: "web-0", container: nil),
        repositoryPath: "/app", workRoot: "/w", setupCommand: nil
    )
    private let local = WorkspaceConfig(repository: "octo/app", location: .local, repositoryPath: "/src/app", workRoot: "/w", setupCommand: nil)
    private let api = WorkspaceConfig(
        name: "api", repository: "octo/app", location: .kubernetes(context: "ctx", namespace: "ns", pod: "api-0", container: nil),
        repositoryPath: "/app", workRoot: "/w", setupCommand: nil
    )

    @Test func groupsLocationsByKindLocalFirst() {
        let groups = ClaudeLocationChooser.groups([web, local, api], prTitle: "Fix typo")
        #expect(groups.map(\.id) == ["ローカル", "Kubernetes"])
        #expect(groups.map { $0.locations.map(\.id) } == [[local.id], [web.id, api.id]])
    }

    @Test func putsLocationNamedInTitleFirstInItsKind() throws {
        let groups = ClaudeLocationChooser.groups([web, local, api], prTitle: "[api] Add awesome feature")
        let kubernetes = try #require(groups.first { $0.id == "Kubernetes" })
        #expect(kubernetes.locations.map(\.id) == [api.id, web.id])
        #expect(kubernetes.location(selected: nil, lastUsed: nil).id == api.id)
    }

    @Test func putsKindWithLocationNamedInTitleBeforeLocal() {
        let groups = ClaudeLocationChooser.groups([web, local, api], prTitle: "[web] Add awesome feature")
        #expect(groups.map(\.id) == ["Kubernetes", "ローカル"])
    }

    @Test func matchesLocationNameIgnoringCase() {
        let groups = ClaudeLocationChooser.groups([web, local, api], prTitle: "[API] Add awesome feature")
        #expect(groups.map { $0.locations.map(\.id) } == [[api.id, web.id], [local.id]])
    }

    @Test func picksSelectedThenLastUsedThenFirstLocation() {
        let kubernetes = ClaudeLocationChooser.groups([web, local, api], prTitle: "Fix typo")[1]
        #expect(kubernetes.location(selected: nil, lastUsed: api.id).id == api.id)
        #expect(kubernetes.location(selected: nil, lastUsed: local.id).id == web.id)
        #expect(kubernetes.location(selected: nil, lastUsed: nil).id == web.id)
        #expect(kubernetes.location(selected: web.id, lastUsed: api.id).id == web.id)
    }
}
