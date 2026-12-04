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

    @Test func groupsLocationsByKindInFirstAppearanceOrder() {
        let groups = ClaudeLocationChooser.groups([web, local, api])
        #expect(groups.map(\.id) == ["Kubernetes", "ローカル"])
        #expect(groups.map { $0.locations.map(\.id) } == [[web.id, api.id], [local.id]])
    }

    @Test func picksSelectedThenLastUsedThenFirstLocation() {
        let kubernetes = ClaudeLocationChooser.groups([web, local, api])[0]
        #expect(kubernetes.location(selected: nil, lastUsed: api.id).id == api.id)
        #expect(kubernetes.location(selected: nil, lastUsed: local.id).id == web.id)
        #expect(kubernetes.location(selected: nil, lastUsed: nil).id == web.id)
        #expect(kubernetes.location(selected: web.id, lastUsed: api.id).id == web.id)
    }
}
