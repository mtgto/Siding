import Foundation
import Testing
@testable import Siding

struct WorkspaceConfigTests {
    private let ref = PRRef(owner: "octo", name: "app", number: 12)

    private func makeDefaults() -> UserDefaults {
        let suite = "WorkspaceConfigTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func pathsAreUnderWorkRootOutsideRepository() {
        let config = WorkspaceConfig(
            repository: "octo/app", location: .local,
            repositoryPath: "/Users/me/src/app", workRoot: "/Users/me/siding", setupCommand: nil
        )
        #expect(config.prDirectory(ref) == "/Users/me/siding/octo/app/pr-12")
        #expect(config.worktreePath(ref) == "/Users/me/siding/octo/app/pr-12/worktree")
        #expect(config.findingsPath(ref) == "/Users/me/siding/octo/app/pr-12/findings.json")
        #expect(!config.worktreePath(ref).hasPrefix(config.repositoryPath + "/"))
    }

    @Test func workRootTrailingSlashIsIgnored() {
        let config = WorkspaceConfig(
            repository: "octo/app", location: .local,
            repositoryPath: "/r", workRoot: "/w/", setupCommand: nil
        )
        #expect(config.prDirectory(ref) == "/w/octo/app/pr-12")
    }

    @Test func roundTripsAllLocationKindsThroughStore() {
        let defaults = makeDefaults()
        let configs = [
            WorkspaceConfig(repository: "a/local", location: .local, repositoryPath: "/r", workRoot: "/w", setupCommand: "pnpm install"),
            WorkspaceConfig(
                repository: "a/k8s",
                location: .kubernetes(context: "ctx", namespace: "ns", pod: "foo-0", container: "app"),
                repositoryPath: "/app", workRoot: "/data/siding", setupCommand: nil
            ),
            WorkspaceConfig(
                repository: "a/k8s-nocontainer",
                location: .kubernetes(context: "ctx", namespace: "ns", pod: "foo-0", container: nil),
                repositoryPath: "/app", workRoot: "/data/siding", setupCommand: nil
            ),
            WorkspaceConfig(
                repository: "a/custom", location: .custom(prefix: "container exec -i siding-spike"),
                repositoryPath: "/work", workRoot: "/siding", setupCommand: nil
            ),
        ]
        let store = WorkspaceConfigStore(defaults: defaults)
        for config in configs { store.save(config) }

        let reloaded = WorkspaceConfigStore(defaults: defaults)
        for config in configs {
            #expect(reloaded.config(for: config.repository) == config)
        }
        #expect(reloaded.configs.count == configs.count)
    }

    @Test func removesConfig() {
        let defaults = makeDefaults()
        let store = WorkspaceConfigStore(defaults: defaults)
        store.save(WorkspaceConfig(repository: "a/b", location: .local, repositoryPath: "/r", workRoot: "/w", setupCommand: nil))
        store.remove(repository: "a/b")
        #expect(store.config(for: "a/b") == nil)
        #expect(WorkspaceConfigStore(defaults: defaults).config(for: "a/b") == nil)
    }

    @Test func draftRequiresOwnerNameAndKindFields() {
        var draft = WorkspaceConfigDraft()
        draft.repository = "octo"
        draft.repositoryPath = "/r"
        draft.workRoot = "/w"
        #expect(draft.config == nil)
        draft.repository = " octo/app "
        #expect(draft.config?.repository == "octo/app")
        draft.kind = .kubernetes
        draft.context = "ctx"
        draft.namespace = "ns"
        #expect(draft.config == nil)
        draft.pod = "foo-0"
        #expect(draft.config?.location == .kubernetes(context: "ctx", namespace: "ns", pod: "foo-0", container: nil))
        draft.kind = .custom
        #expect(draft.config == nil)
        draft.prefix = "container exec -it x"
        #expect(draft.config?.location == .custom(prefix: "container exec -it x"))
    }

    @Test func draftRoundTripsConfig() {
        let config = WorkspaceConfig(
            repository: "a/k8s",
            location: .kubernetes(context: "ctx", namespace: "ns", pod: "foo-0", container: "app"),
            repositoryPath: "/app", workRoot: "/data", setupCommand: "bundle install"
        )
        #expect(WorkspaceConfigDraft(config).config == config)
    }
}
