import SwiftTerm
import SwiftUI

/// SwiftTerm のターミナルでプロセスを起動して持っておく。
/// SwiftUI のビューが作り直されても (ペインを隠して出し直しても) プロセスが続くように、ビューは ClaudePane が持つこちらで保持する
final class ClaudeTerminalHost: ClaudeTerminal, LocalProcessTerminalViewDelegate {
    let view: LocalProcessTerminalView
    private weak var pane: ClaudePane?
    private var controlJMonitor: Any?

    init(launch: TerminalLaunch, pane: ClaudePane) {
        self.pane = pane
        view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
        view.processDelegate = self
        // SwiftTerm は Ctrl+J を入力メソッドに渡さず LF として送る。
        // macSKK などが Ctrl+J をモード切り替えに使うので、入力メソッドにだけ渡してターミナルには送らない
        controlJMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            guard let view, view.window?.firstResponder === view,
                  event.modifierFlags.intersection([.shift, .control, .option, .command]) == .control,
                  event.charactersIgnoringModifiers == "j" else { return event }
            _ = view.inputContext?.handleEvent(event)
            return nil
        }
        view.startProcess(
            executable: launch.executable,
            args: launch.args,
            environment: launch.environment.map { "\($0.key)=\($0.value)" },
            currentDirectory: nil
        )
    }

    isolated deinit {
        if let controlJMonitor { NSEvent.removeMonitor(controlJMonitor) }
    }

    func send(_ text: String) {
        view.send(txt: text)
    }

    func focus() {
        view.window?.makeFirstResponder(view)
    }

    func terminate() {
        view.terminate()
    }

    // MARK: - LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        pane?.processTerminated(self, exitCode: exitCode)
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        pane?.processFailedToStart(self, message: "プロセスを起動できませんでした: \(error)")
    }
}

/// ClaudeTerminalHost のターミナルを表示する
struct ClaudeTerminalView: NSViewRepresentable {
    let host: ClaudeTerminalHost

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if host.view.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            attach(to: container)
        }
    }

    private func attach(to container: NSView) {
        host.view.removeFromSuperview()
        host.view.frame = container.bounds
        host.view.autoresizingMask = [.width, .height]
        container.addSubview(host.view)
    }
}

/// レビューウィンドウの下部のペイン。状態に応じてターミナル、準備中、チェックアウトの設定の選択、切断、エラーを出す
struct ClaudePaneView: View {
    let pane: ClaudePane

    var body: some View {
        VStack(spacing: 0) {
            if let notice = pane.notice, pane.state == .running {
                banner(Label(notice, systemImage: "exclamationmark.triangle"))
            }
            if case .exited(let code) = pane.state {
                banner(
                    HStack {
                        Label(code.map { "切断されました (終了コード \($0))" } ?? "切断されました", systemImage: "bolt.horizontal.circle")
                        Spacer()
                        if pane.sessionMayBeMissing {
                            Text("セッションが見つからなかった可能性があります")
                                .foregroundStyle(.secondary)
                            Button("新しいセッションで開始") { Task { await pane.startNewSession() } }
                                .disabled(pane.isLocked)
                        }
                        Button("再接続") { Task { await pane.reconnect() } }
                            .disabled(pane.isLocked)
                            .keyboardShortcut(.defaultAction)
                    }
                )
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch pane.state {
        case .notConfigured:
            EmptyView()
        case .preparing:
            ProgressView("worktree を準備しています…")
        case .choosingProfile(let profiles):
            CheckoutProfileChooser(profiles: profiles) { choice in
                Task { await pane.chooseProfile(choice) }
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("Claude を起動できませんでした", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
                    .textSelection(.enabled)
            } actions: {
                Button("再試行") { Task { await pane.start() } }
            }
        case .running, .exited:
            // 切断後もターミナルの最後の画面は残しておく
            if let host = pane.terminal as? ClaudeTerminalHost {
                ClaudeTerminalView(host: host)
            }
        }
    }

    private func banner(_ content: some View) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
    }
}

/// 置き場所が複数あるリポジトリで、Claude をどこで起動するかを選ぶ。
/// 置き場所は種類 (ローカル / Kubernetes / コンテナ) ごとに 1 つのボタンにまとめ、同じ種類が複数あればボタンの横の Picker でどれで起動するかを選ぶ。
/// 前回使った置き場所の種類を既定のボタンにして、Picker でもその置き場所を選んでおく。
/// チェックアウトの設定がある置き場所は、さらに横の Picker で worktree を初めて作るときの設定も選んでおけるようにする
struct ClaudeLocationChooser: View {
    /// 同じ種類の置き場所。1 つのボタンにまとめる
    struct LocationGroup: Identifiable {
        /// 置き場所の種類の名前
        let id: String
        /// 1 つ以上
        var locations: [WorkspaceConfig]

        /// 起動する置き場所。Picker で選んだもの、前回使ったもの、最初のものの順に探す
        func location(selected: UUID?, lastUsed: UUID?) -> WorkspaceConfig {
            locations.first { $0.id == selected } ?? locations.first { $0.id == lastUsed } ?? locations[0]
        }
    }

    /// 置き場所を種類ごとにまとめる。種類も置き場所も最初に出てきた順に並べる
    static func groups(_ locations: [WorkspaceConfig]) -> [LocationGroup] {
        var groups: [LocationGroup] = []
        for location in locations {
            let kind = location.location.kindLabel
            if let index = groups.firstIndex(where: { $0.id == kind }) {
                groups[index].locations.append(location)
            } else {
                groups.append(LocationGroup(id: kind, locations: [location]))
            }
        }
        return groups
    }

    let locations: [WorkspaceConfig]
    let lastUsed: UUID?
    /// 設定のない置き場所では nil
    let choose: (WorkspaceConfig, CheckoutChoice?) -> Void

    /// 種類ごとに Picker で選んだ置き場所
    @State private var selectedLocations: [String: UUID] = [:]
    /// 置き場所ごとに Picker で選んだ設定。選んでいなければ最初の設定
    @State private var checkouts: [UUID: CheckoutChoice] = [:]

    var body: some View {
        VStack(spacing: 12) {
            Text("Claude を起動する置き場所を選んでください")
                .font(.headline)
            HStack(spacing: 16) {
                ForEach(Self.groups(locations)) { group in
                    let location = selection(in: group)
                    HStack(spacing: 4) {
                        locationButton(group, location)
                        if group.locations.count > 1 {
                            locationPicker(group)
                        }
                        if !location.checkoutProfiles.isEmpty {
                            checkoutPicker(location)
                        }
                    }
                }
            }
            if locations.contains(where: { !$0.checkoutProfiles.isEmpty }) {
                Text("worktree がすでにあれば、チェックアウトの設定は使わずにそのまま開きます")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func selection(in group: LocationGroup) -> WorkspaceConfig {
        group.location(selected: selectedLocations[group.id], lastUsed: lastUsed)
    }

    @ViewBuilder
    private func locationButton(_ group: LocationGroup, _ location: WorkspaceConfig) -> some View {
        let button = Button(group.locations.count == 1 ? location.name : group.id) { choose(location, checkout(for: location)) }
            .help(location.id == lastUsed ? "前回使った置き場所: \(location.location.summary)" : location.location.summary)
        if group.locations.contains(where: { $0.id == lastUsed }) {
            button
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        } else {
            button
        }
    }

    private func locationPicker(_ group: LocationGroup) -> some View {
        // メニューを開いたときだけ置き場所の説明を並べ、閉じているときは名前だけにする。
        // Picker のポップアップボタンは一番長い項目の幅になるので、名前の幅で済む Menu の中に Picker を置く
        Menu(selection(in: group).name) {
            Picker("置き場所", selection: Binding(
                get: { selection(in: group).id },
                set: { selectedLocations[group.id] = $0 }
            )) {
                ForEach(group.locations) { location in
                    Text("\(location.name) — \(location.location.summary)")
                        .tag(location.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .fixedSize()
    }

    private func checkoutPicker(_ location: WorkspaceConfig) -> some View {
        Picker("チェックアウトの設定", selection: Binding(
            get: { checkout(for: location) ?? .all },
            set: { checkouts[location.id] = $0 }
        )) {
            ForEach(location.checkoutProfiles) { profile in
                Text(profile.name).tag(CheckoutChoice.profile(profile))
            }
            Text("すべて").tag(CheckoutChoice.all)
        }
        .labelsHidden()
        .fixedSize()
        .help("worktree を初めて作るときにチェックアウトするディレクトリ")
    }

    private func checkout(for location: WorkspaceConfig) -> CheckoutChoice? {
        checkouts[location.id] ?? location.checkoutProfiles.first.map(CheckoutChoice.profile)
    }
}

/// worktree を初めて作るときに、どのチェックアウトの設定で作るかを選ぶ。最初の設定を既定のボタンにする
struct CheckoutProfileChooser: View {
    let profiles: [WorkspaceConfig.CheckoutProfile]
    let choose: (CheckoutChoice) -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("worktree にチェックアウトするディレクトリを選んでください")
                .font(.headline)
            HStack {
                ForEach(profiles) { profile in
                    let button = Button(profile.name) { choose(.profile(profile)) }
                        .help(profile.directories.joined(separator: "\n"))
                    if profile.id == profiles.first?.id {
                        button
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(.borderedProminent)
                    } else {
                        button
                    }
                }
                Button("すべてチェックアウト") { choose(.all) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
