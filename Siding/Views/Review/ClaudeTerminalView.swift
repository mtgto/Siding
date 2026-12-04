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

/// 置き場所が複数あるリポジトリで、Claude をどこで起動するかを選ぶ。前回使った置き場所を既定のボタンにする。
/// チェックアウトの設定がある置き場所は、ボタンの横の Picker で worktree を初めて作るときの設定も選んでおけるようにする
struct ClaudeLocationChooser: View {
    let locations: [WorkspaceConfig]
    let lastUsed: UUID?
    /// 設定のない置き場所では nil
    let choose: (WorkspaceConfig, CheckoutChoice?) -> Void

    /// 置き場所ごとに Picker で選んだ設定。選んでいなければ最初の設定
    @State private var checkouts: [UUID: CheckoutChoice] = [:]

    var body: some View {
        VStack(spacing: 12) {
            Text("Claude を起動する置き場所を選んでください")
                .font(.headline)
            HStack(spacing: 16) {
                ForEach(locations) { location in
                    HStack(spacing: 4) {
                        locationButton(location)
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

    @ViewBuilder
    private func locationButton(_ location: WorkspaceConfig) -> some View {
        let button = Button(location.name) { choose(location, checkout(for: location)) }
        if location.id == lastUsed {
            button
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .help("前回使った置き場所: \(location.location.summary)")
        } else {
            button
                .help(location.location.summary)
        }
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
