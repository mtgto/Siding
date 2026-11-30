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
        #expect(config.findingsPath(ref) == "/Users/me/siding/octo/app/pr-12/worktree/.siding/findings.json")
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
                repository: "a/container", location: .container(engine: .container, name: "siding-spike"),
                repositoryPath: "/work", workRoot: "/siding", setupCommand: nil
            ),
        ]
        let store = WorkspaceConfigStore(defaults: defaults)
        for config in configs { store.save(config) }

        let reloaded = WorkspaceConfigStore(defaults: defaults)
        for config in configs {
            #expect(reloaded.config(id: config.id) == config)
        }
        #expect(reloaded.configs.count == configs.count)
    }

    @Test func removesConfig() {
        let defaults = makeDefaults()
        let store = WorkspaceConfigStore(defaults: defaults)
        let config = WorkspaceConfig(repository: "a/b", location: .local, repositoryPath: "/r", workRoot: "/w", setupCommand: nil)
        store.save(config)
        store.remove(id: config.id)
        #expect(store.configs(for: "a/b").isEmpty)
        #expect(WorkspaceConfigStore(defaults: defaults).configs(for: "a/b").isEmpty)
    }

    @Test func keepsSeveralLocationsForOneRepository() {
        // 同じ monorepo をローカルと Pod の両方に clone している
        let defaults = makeDefaults()
        let store = WorkspaceConfigStore(defaults: defaults)
        let local = WorkspaceConfig(name: "ローカル", repository: "a/mono", location: .local, repositoryPath: "/r", workRoot: "/w", setupCommand: nil)
        let pod = WorkspaceConfig(
            name: "Pod", repository: "a/mono",
            location: .kubernetes(context: "c", namespace: "n", pod: "p-0", container: nil),
            repositoryPath: "/app", workRoot: "/data", setupCommand: nil
        )
        store.save(local)
        store.save(pod)
        store.save(WorkspaceConfig(repository: "a/other", location: .local, repositoryPath: "/o", workRoot: "/w", setupCommand: nil))
        #expect(WorkspaceConfigStore(defaults: defaults).configs(for: "a/mono") == [pod, local])

        // 編集は id で同じものを置き換える
        var renamed = local
        renamed.repositoryPath = "/r2"
        store.save(renamed)
        #expect(store.configs(for: "a/mono") == [pod, renamed])
    }

    @Test func decodesConfigsSavedBeforeLocationsHadIDs() throws {
        let defaults = makeDefaults()
        let legacy = #"[{"repository":"mtgto\/Siding","location":{"local":{}},"repositoryPath":"\/root\/Siding","workRoot":"\/root\/siding"}]"#
        defaults.set(Data(legacy.utf8), forKey: "WorkspaceConfigs")
        let config = try #require(WorkspaceConfigStore(defaults: defaults).configs(for: "mtgto/Siding").first)
        #expect(config.name == "ローカル")
        #expect(config.workRoot == "/root/siding")
        // 付けた id は保存されて、次に読んでも同じ (セッションの記録のキーに使うため)
        #expect(WorkspaceConfigStore(defaults: defaults).config(id: config.id) == config)
    }

    @Test func draftRequiresOwnerNameAndKindFields() {
        var draft = WorkspaceConfigDraft()
        draft.repository = "octo"
        draft.repositoryPath = "/r"
        draft.workRoot = "/w"
        #expect(draft.config == nil)
        draft.repository = " octo/app "
        #expect(draft.config?.repository == "octo/app")
        // 名前が空なら種類の名前にする
        #expect(draft.config?.name == "ローカル")
        draft.name = " 手元 "
        #expect(draft.config?.name == "手元")
        draft.kind = .kubernetes
        draft.context = "ctx"
        draft.namespace = "ns"
        #expect(draft.config == nil)
        draft.pod = "foo-0"
        #expect(draft.config?.location == .kubernetes(context: "ctx", namespace: "ns", pod: "foo-0", container: nil))
        draft.kind = .container
        #expect(draft.config == nil)
        draft.engine = .podman
        draft.containerName = " siding-dev "
        #expect(draft.config?.location == .container(engine: .podman, name: "siding-dev"))
        // exec のオプションとして読まれる名前は受け付けない
        draft.containerName = "--privileged"
        #expect(draft.config == nil)
    }

    @Test func draftRoundTripsContainer() {
        let config = WorkspaceConfig(
            name: "dev", repository: "a/b", location: .container(engine: .container, name: "siding-dev"),
            repositoryPath: "/work", workRoot: "/siding", setupCommand: nil
        )
        #expect(WorkspaceConfigDraft(config).config == config)
    }

    /// 保存形式 (Swift が enum に合成する形)。変わると保存済みの設定が読めなくなる
    @Test func encodesLocationInSynthesizedShape() throws {
        func json(_ location: WorkspaceConfig.Location) throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return String(decoding: try encoder.encode(location), as: UTF8.self)
        }
        #expect(try json(.local) == #"{"local":{}}"#)
        #expect(try json(.kubernetes(context: "c", namespace: "n", pod: "p", container: nil)) == #"{"kubernetes":{"context":"c","namespace":"n","pod":"p"}}"#)
        #expect(try json(.kubernetes(context: "c", namespace: "n", pod: "p", container: "app")) == #"{"kubernetes":{"container":"app","context":"c","namespace":"n","pod":"p"}}"#)
        #expect(try json(.container(engine: .docker, name: "x")) == #"{"container":{"engine":"docker","name":"x"}}"#)
    }

    @Test func skipsUnreadableConfigsAndKeepsOthers() throws {
        let defaults = makeDefaults()
        let id1 = UUID(), id2 = UUID()
        let saved = """
        [
          {"id":"\(id1)","name":"不明","repository":"a/b","location":{"unknown":{}},"repositoryPath":"/work","workRoot":"/siding"},
          {"id":"\(id2)","name":"手元","repository":"a/b","location":{"local":{}},"repositoryPath":"/r","workRoot":"/w"}
        ]
        """
        defaults.set(Data(saved.utf8), forKey: "WorkspaceConfigs")
        let store = WorkspaceConfigStore(defaults: defaults)
        // 読めない置き場所だけが捨てられて、ほかの置き場所は残る
        #expect(store.config(id: id1) == nil)
        #expect(store.config(id: id2)?.location == .local)
    }
}
